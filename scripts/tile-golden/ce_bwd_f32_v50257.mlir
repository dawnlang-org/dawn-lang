cuda_tile.module @m {
  entry @ce_bwd_f32_v50257(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<i32>, %arg5: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg1 : tile<ptr<i32>>
    %2 = make_tensor_view %1, shape = [17], strides = [1] : tensor_view<17xi32, strides=[1]>
    %3 = make_partition_view %2 : partition_view<tile=(1), padding_value = zero, tensor_view<17xi32, strides=[1]>, dim_map=[0]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8 = load_view_tko weak %3[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %9 = reshape %7 : tile<1xi32> -> tile<i32>
    %10 = cmpi equal %9, %arg4, signed : tile<i32> -> tile<i1>
    %11 = if %10 -> (token) {
      %12 = constant <f32: 0.0> : tile<1x1024xf32>
      %13 = assume div_by<16>, %arg5 : tile<ptr<f32>>
      %14 = make_tensor_view %13, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xf32, strides=[50257, 1]>
      %15 = make_partition_view %14 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>
      %16, %17, %18 = get_tile_block_id : tile<i32>
      %19 = store_view_tko weak %12, %15[%4, %17] token=%0 : tile<1x1024xf32>, partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      yield %19 : token
    } else {
      %20 = assume div_by<16>, %arg0 : tile<ptr<f32>>
      %21 = make_tensor_view %20, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xf32, strides=[50257, 1]>
      %22 = make_partition_view %21 : partition_view<tile=(1x1024), padding_value = neg_inf, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>
      %23, %24, %25 = get_tile_block_id : tile<i32>
      %26, %27 = load_view_tko weak %22[%4, %24] token=%0 : partition_view<tile=(1x1024), padding_value = neg_inf, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1024xf32>, token
      %28 = assume div_by<16>, %arg2 : tile<ptr<f32>>
      %29 = make_tensor_view %28, shape = [17], strides = [1] : tensor_view<17xf32, strides=[1]>
      %30 = make_partition_view %29 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>
      %31, %32 = load_view_tko weak %30[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xf32>, token
      %33 = reshape %31 : tile<1xf32> -> tile<f32>
      %34 = assume div_by<16>, %arg3 : tile<ptr<f32>>
      %35 = make_tensor_view %34, shape = [17], strides = [1] : tensor_view<17xf32, strides=[1]>
      %36 = make_partition_view %35 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>
      %37, %38 = load_view_tko weak %36[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<17xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xf32>, token
      %39 = reshape %37 : tile<1xf32> -> tile<f32>
      %40 = reshape %33 : tile<f32> -> tile<1x1xf32>
      %41 = broadcast %40 : tile<1x1xf32> -> tile<1x1024xf32>
      %42 = subf %26, %41 rounding<nearest_even> : tile<1x1024xf32>
      %43 = exp %42 : tile<1x1024xf32>
      %44, %45, %46 = get_tile_block_id : tile<i32>
      %47 = constant <i32: 1024> : tile<i32>
      %48 = muli %45, %47 : tile<i32>
      %49 = reshape %48 : tile<i32> -> tile<1x1xi32>
      %50 = broadcast %49 : tile<1x1xi32> -> tile<1x1024xi32>
      %51 = iota : tile<1xi32>
      %52 = reshape %51 : tile<1xi32> -> tile<1x1xi32>
      %53 = broadcast %52 : tile<1x1xi32> -> tile<1x1024xi32>
      %54 = constant <i32: 0> : tile<1x1024xi32>
      %55 = muli %53, %54 : tile<1x1024xi32>
      %56 = addi %50, %55 : tile<1x1024xi32>
      %57 = iota : tile<1024xi32>
      %58 = reshape %57 : tile<1024xi32> -> tile<1x1024xi32>
      %59 = addi %56, %58 : tile<1x1024xi32>
      %60 = reshape %9 : tile<i32> -> tile<1x1xi32>
      %61 = broadcast %60 : tile<1x1xi32> -> tile<1x1024xi32>
      %62 = cmpi equal %59, %61, signed : tile<1x1024xi32> -> tile<1x1024xi1>
      %63 = constant <i32: 50257> : tile<1x1024xi32>
      %64 = cmpi less_than %59, %63, signed : tile<1x1024xi32> -> tile<1x1024xi1>
      %65 = constant <i1: 0> : tile<1x1024xi1>
      %66 = select %62, %64, %65 : tile<1x1024xi1>, tile<1x1024xi1>
      %67 = constant <f32: 1.0> : tile<1x1024xf32>
      %68 = constant <f32: 0.0> : tile<1x1024xf32>
      %69 = select %66, %67, %68 : tile<1x1024xi1>, tile<1x1024xf32>
      %70 = constant <f32: 1.0> : tile<1x1024xf32>
      %71 = mulf %70, %69 rounding<nearest_even> : tile<1x1024xf32>
      %72 = subf %43, %71 rounding<nearest_even> : tile<1x1024xf32>
      %73 = reshape %39 : tile<f32> -> tile<1x1xf32>
      %74 = broadcast %73 : tile<1x1xf32> -> tile<1x1024xf32>
      %75 = mulf %72, %74 rounding<nearest_even> : tile<1x1024xf32>
      %76 = assume div_by<16>, %arg5 : tile<ptr<f32>>
      %77 = make_tensor_view %76, shape = [17, 50257], strides = [50257, 1] : tensor_view<17x50257xf32, strides=[50257, 1]>
      %78 = make_partition_view %77 : partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>
      %79 = store_view_tko weak %75, %78[%4, %24] token=%0 : tile<1x1024xf32>, partition_view<tile=(1x1024), padding_value = zero, tensor_view<17x50257xf32, strides=[50257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      yield %79 : token
    }
    return
  }
}
