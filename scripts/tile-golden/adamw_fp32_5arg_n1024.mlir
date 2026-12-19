cuda_tile.module @m {
  entry @adamw_fp32_5arg_n1024(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 256> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = reshape %5 : tile<i32> -> tile<1xi32>
    %7 = broadcast %6 : tile<1xi32> -> tile<256xi32>
    %8 = iota : tile<256xi32>
    %9 = addi %7, %8 : tile<256xi32>
    %10 = constant <i32: 1024> : tile<256xi32>
    %11 = cmpi less_than %9, %10, signed : tile<256xi32> -> tile<256xi1>
    %12 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %13 = make_tensor_view %12, shape = [1024], strides = [1] : tensor_view<1024xf32, strides=[1]>
    %14 = make_partition_view %13 : partition_view<tile=(256), padding_value = zero, tensor_view<1024xf32, strides=[1]>, dim_map=[0]>
    %15, %16, %17 = get_tile_block_id : tile<i32>
    %18, %19 = load_view_tko weak %14[%15] token=%0 : partition_view<tile=(256), padding_value = zero, tensor_view<1024xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<256xf32>, token
    %20 = constant <f32: 0.0> : tile<256xf32>
    %21 = reshape %arg2 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %22 = broadcast %21 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %23 = offset %22, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %24, %25 = load_ptr_tko weak %23, %11, %20 token=%19 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %26 = reshape %arg3 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %27 = broadcast %26 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %28 = offset %27, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %29, %30 = load_ptr_tko weak %28, %11, %20 token=%25 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %31 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %32 = make_tensor_view %31, shape = [1024], strides = [1] : tensor_view<1024xf32, strides=[1]>
    %33 = make_partition_view %32 : partition_view<tile=(256), padding_value = zero, tensor_view<1024xf32, strides=[1]>, dim_map=[0]>
    %34, %35 = load_view_tko weak %33[%15] token=%0 : partition_view<tile=(256), padding_value = zero, tensor_view<1024xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<256xf32>, token
    %36 = constant <i32: 0> : tile<i32>
    %37 = reshape %36 : tile<i32> -> tile<1xi32>
    %38 = broadcast %37 : tile<1xi32> -> tile<8xi32>
    %39 = iota : tile<8xi32>
    %40 = addi %38, %39 : tile<8xi32>
    %41 = reshape %arg4 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %42 = broadcast %41 : tile<1xptr<f32>> -> tile<8xptr<f32>>
    %43 = offset %42, %40 : tile<8xptr<f32>>, tile<8xi32> -> tile<8xptr<f32>>
    %44, %45 = load_ptr_tko weak %43 token=%0 : tile<8xptr<f32>> -> tile<8xf32>, token
    %46 = constant <i32: 0> : tile<i32>
    %47 = extract %44[%46] : tile<8xf32> -> tile<1xf32>
    %48 = constant <i32: 1> : tile<i32>
    %49 = extract %44[%48] : tile<8xf32> -> tile<1xf32>
    %50 = constant <i32: 2> : tile<i32>
    %51 = extract %44[%50] : tile<8xf32> -> tile<1xf32>
    %52 = constant <i32: 3> : tile<i32>
    %53 = extract %44[%52] : tile<8xf32> -> tile<1xf32>
    %54 = constant <i32: 4> : tile<i32>
    %55 = extract %44[%54] : tile<8xf32> -> tile<1xf32>
    %56 = constant <i32: 5> : tile<i32>
    %57 = extract %44[%56] : tile<8xf32> -> tile<1xf32>
    %58 = constant <i32: 6> : tile<i32>
    %59 = extract %44[%58] : tile<8xf32> -> tile<1xf32>
    %60 = constant <i32: 7> : tile<i32>
    %61 = extract %44[%60] : tile<8xf32> -> tile<1xf32>
    %62 = broadcast %61 : tile<1xf32> -> tile<256xf32>
    %63 = mulf %34, %62 rounding<nearest_even> : tile<256xf32>
    %64 = mulf %47, %53 rounding<nearest_even> : tile<1xf32>
    %65 = constant <f32: 0.0> : tile<1xf32>
    %66 = subf %65, %64 rounding<nearest_even> : tile<1xf32>
    %67 = broadcast %66 : tile<1xf32> -> tile<256xf32>
    %68 = fma %67, %18, %18 rounding<nearest_even> : tile<256xf32>
    %69 = constant <f32: 1.0> : tile<1xf32>
    %70 = subf %69, %49 rounding<nearest_even> : tile<1xf32>
    %71 = broadcast %49 : tile<1xf32> -> tile<256xf32>
    %72 = mulf %71, %24 rounding<nearest_even> : tile<256xf32>
    %73 = broadcast %70 : tile<1xf32> -> tile<256xf32>
    %74 = fma %73, %63, %72 rounding<nearest_even> : tile<256xf32>
    %75 = subf %69, %51 rounding<nearest_even> : tile<1xf32>
    %76 = mulf %63, %63 rounding<nearest_even> : tile<256xf32>
    %77 = broadcast %51 : tile<1xf32> -> tile<256xf32>
    %78 = mulf %77, %29 rounding<nearest_even> : tile<256xf32>
    %79 = broadcast %75 : tile<1xf32> -> tile<256xf32>
    %80 = fma %79, %76, %78 rounding<nearest_even> : tile<256xf32>
    %81 = mulf %47, %57 rounding<nearest_even> : tile<1xf32>
    %82 = broadcast %59 : tile<1xf32> -> tile<256xf32>
    %83 = mulf %80, %82 rounding<nearest_even> : tile<256xf32>
    %84 = sqrt %83 rounding<nearest_even> : tile<256xf32>
    %85 = broadcast %55 : tile<1xf32> -> tile<256xf32>
    %86 = addf %84, %85 rounding<nearest_even> : tile<256xf32>
    %87 = divf %74, %86 rounding<nearest_even> : tile<256xf32>
    %88 = broadcast %81 : tile<1xf32> -> tile<256xf32>
    %89 = mulf %88, %87 rounding<nearest_even> : tile<256xf32>
    %90 = subf %68, %89 rounding<nearest_even> : tile<256xf32>
    %91 = store_view_tko weak %90, %14[%15] token=%30 : tile<256xf32>, partition_view<tile=(256), padding_value = zero, tensor_view<1024xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> token
    %92 = store_ptr_tko weak %23, %74, %11 token=%91 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    %93 = store_ptr_tko weak %28, %80, %11 token=%92 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    return
  }
}
